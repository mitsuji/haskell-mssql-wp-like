-- | 'SqlValue' の行と "WpLike.Model" の型の変換
--
-- HDBC の行は @[SqlValue]@。列の順序は各 SELECT 文の列の並びに合わせる。
-- 型が合わない値はプログラムの誤りなので、'fromSql' と同じく例外にする。
module WpLike.Backend.HDBC.Convert
  ( -- * 値
    int
  , text
  , maybeText
  , bool
  , utcTime
  , maybeUtcTime
  , role
  , postStatus
    -- * 行
  , userColumns
  , toUser
  , postColumns
  , toPost
  , CategoryRow (..)
  , toCategoryRow
  , categoryColumns
  , toCategory
    -- * パラメーター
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

-- | datetime2 の列は 'SqlLocalTime'（タイムゾーンなし）で返る。DB には UTC で入れている。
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

-- | 'toUser' が受け取る列（テーブルの別名 u）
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

-- | 'toPost' が受け取る列（posts p と users u の結合）。カテゴリは別に読む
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

-- | 記事に付いたカテゴリの行: post_id, category_id, name, slug
data CategoryRow = CategoryRow Int CategoryRef

toCategoryRow :: [SqlValue] -> CategoryRow
toCategoryRow = \case
  [p, c, n, s] -> CategoryRow (int p) CategoryRef {categoryId = int c, name = text n, slug = text s}
  row -> error ("unexpected category row: " <> show row)

-- | 'toCategory' が受け取る列（テーブルの別名 c）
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
