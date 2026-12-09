-- | Conversion between 'SqlValue' rows and "WpLike.Model" types
--
-- An HDBC row is @[SqlValue]@. The column order matches the column list of each SELECT statement.
-- A value of the wrong type is a programming error, so it raises an exception, like 'fromSql'.
module WpLike.Backend.HDBC.Convert
  ( -- * Values
    int
  , text
  , maybeText
  , bool
  , utcTime
  , maybeUtcTime
  , role
  , postStatus
    -- * Rows
  , userColumns
  , toUser
  , postColumns
  , toPost
  , CategoryRow (..)
  , toCategoryRow
  , categoryColumns
  , toCategory
    -- * Parameters
  , textParam
  , maybeParam
  ) where

import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (LocalTime, UTCTime, localTimeToUTC, utc)
import Database.HDBC (SqlValue (..), fromSql, toSql)
import WpLike.Model

int :: SqlValue -> Int
int = fromSql

text :: SqlValue -> Text
text = T.pack . fromSql

maybeText :: SqlValue -> Maybe Text
maybeText = fmap T.pack . fromSql

bool :: SqlValue -> Bool
bool = fromSql

-- | datetime2 columns come back as 'SqlLocalTime' (no time zone). The DB stores UTC.
utcTime :: SqlValue -> UTCTime
utcTime v = localTimeToUTC utc (fromSql v :: LocalTime)

maybeUtcTime :: SqlValue -> Maybe UTCTime
maybeUtcTime SqlNull = Nothing
maybeUtcTime v = Just (utcTime v)

role :: SqlValue -> Role
role = either error id . parseRole . text

postStatus :: SqlValue -> PostStatus
postStatus = either error id . parseStatus . text

textParam :: Text -> SqlValue
textParam = toSql . T.unpack

maybeParam :: (a -> SqlValue) -> Maybe a -> SqlValue
maybeParam = maybe SqlNull

------------------------------------------------------------------------------

-- | Columns taken by 'toUser' (table alias u)
userColumns :: String
userColumns =
  "u.user_id, u.login_name, u.email, u.display_name, u.role, u.is_active, u.created_at, u.updated_at"

toUser :: [SqlValue] -> User
toUser = \case
  [i, l, e, d, r, a, c, up] ->
    User
      { userId = int i
      , loginName = text l
      , email = text e
      , displayName = text d
      , role = role r
      , isActive = bool a
      , createdAt = utcTime c
      , updatedAt = utcTime up
      }
  row -> error ("unexpected user row: " <> show row)

-- | Columns taken by 'toPost' (join of posts p and users u). Categories are read separately
postColumns :: String
postColumns =
  "p.post_id, p.author_id, u.display_name, p.title, p.slug, p.excerpt, p.content, p.status,"
    <> " p.published_at, p.created_at, p.updated_at"

toPost :: [CategoryRef] -> [SqlValue] -> Post
toPost cats = \case
  [i, a, d, t, s, ex, co, st, pub, c, up] ->
    Post
      { postId = int i
      , authorId = int a
      , authorDisplayName = text d
      , title = text t
      , slug = text s
      , excerpt = maybeText ex
      , content = text co
      , status = postStatus st
      , publishedAt = maybeUtcTime pub
      , createdAt = utcTime c
      , updatedAt = utcTime up
      , categories = cats
      }
  row -> error ("unexpected post row: " <> show row)

-- | A row of a category attached to a post: post_id, category_id, name, slug
data CategoryRow = CategoryRow Int CategoryRef

toCategoryRow :: [SqlValue] -> CategoryRow
toCategoryRow = \case
  [p, c, n, s] -> CategoryRow (int p) CategoryRef {categoryId = int c, name = text n, slug = text s}
  row -> error ("unexpected category row: " <> show row)

-- | Columns taken by 'toCategory' (table alias c)
categoryColumns :: String
categoryColumns = "c.category_id, c.name, c.slug, c.description, c.created_at, c.updated_at"

toCategory :: [SqlValue] -> Category
toCategory = \case
  [i, n, s, d, c, up] ->
    Category
      { categoryId = int i
      , name = text n
      , slug = text s
      , description = maybeText d
      , createdAt = utcTime c
      , updatedAt = utcTime up
      }
  row -> error ("unexpected category row: " <> show row)
