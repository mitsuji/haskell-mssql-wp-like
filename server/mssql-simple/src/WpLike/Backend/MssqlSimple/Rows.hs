{-# OPTIONS_GHC -Wno-orphans #-}

-- | ストアドの結果の行を "WpLike.Model" の型で受け取る（mssql-simple の 'FromRow'）
--
-- 'FromRow' は列の順序で受け取る。列の並びは ../sql/04_create_functions.sql の
-- fn_user_rows / fn_post_rows と ../sql/05_create_procedures.sql の結果セットに合わせる
-- （../sql/tests/01_test_util.sql の test_util.*_row と同じ並び）。
--
-- "WpLike.Model" は DB のライブラリに依存しないので、インスタンスはここで定義する（orphan）。
module WpLike.Backend.MssqlSimple.Rows
  ( WithTotal (..)
  ) where

import Data.Aeson (eitherDecodeStrict)
import Data.ByteString (ByteString)
import Data.Proxy (Proxy (..))
import Data.Text (Text)
import Data.Text.Encoding (decodeLatin1, decodeUtf8', encodeUtf8)
import Database.MSSQLServer.Query (FromField (..), FromRow (..), ToParam (..), field)
import Database.Tds.Message (RawBytes, TypeInfo)
import WpLike.Model

-- | varchar の列を 'Text' で受け取る。
--
-- mssql-simple は varchar を 'ByteString' でしか受け取れない（'Text' は nvarchar だけ）。
-- varchar の列（role, status, slug, password_hash）は CHECK 制約などで ASCII に限っているので、
-- UTF-8（ASCII の上位互換）としてデコードする。
newtype Varchar = Varchar Text

instance FromField Varchar where
  fromField ti rb = Varchar <$> varcharText ti rb

varcharText :: TypeInfo -> RawBytes -> Either String Text
varcharText ti rb = do
  b <- fromField ti rb :: Either String ByteString
  either (Left . show) Right (decodeUtf8' b)

varchar :: Varchar -> Text
varchar (Varchar t) = t

instance FromField Role where fromField ti rb = varcharText ti rb >>= parseRole

instance ToParam Role where
  toParamValue = toParamValue . roleText
  nullParamValue _ = nullParamValue (Proxy :: Proxy Text)

instance FromField PostStatus where fromField ti rb = varcharText ti rb >>= parseStatus

instance ToParam PostStatus where
  toParamValue = toParamValue . statusText
  nullParamValue _ = nullParamValue (Proxy :: Proxy Text)

-- | fn_user_rows の列
instance FromRow User where
  fromRow =
    User <$> field <*> field <*> field <*> field <*> field <*> field <*> field <*> field

-- | user_get_auth の行（fn_user_rows の列 + password_hash (varchar)）
instance FromRow AuthUser where
  fromRow = AuthUser <$> fromRow <*> (decodeLatin1 <$> field)

-- | session_get_user の行（fn_user_rows の列 + expires_at）
instance FromRow SessionUser where
  fromRow = SessionUser <$> fromRow <*> field

-- | categories_json 列（JSON 文字列）をデコードして受け取る
newtype CategoryRefs = CategoryRefs [CategoryRef]

instance FromField CategoryRefs where
  fromField ti rb = do
    t <- fromField ti rb :: Either String Text
    CategoryRefs <$> eitherDecodeStrict (encodeUtf8 t)

-- | fn_post_rows の列
instance FromRow Post where
  fromRow = do
    postId <- field
    authorId <- field
    authorDisplayName <- field
    title <- field
    slug <- varchar <$> field
    excerpt <- field
    content <- field
    status <- field
    publishedAt <- field
    createdAt <- field
    updatedAt <- field
    CategoryRefs categories <- field
    pure Post {..}

-- | category_create / category_update の行
instance FromRow Category where
  fromRow = do
    categoryId <- field
    name <- field
    slug <- varchar <$> field
    description <- field
    createdAt <- field
    updatedAt <- field
    pure Category {..}

-- | category_list の行（記事数付き）
instance FromRow CategoryStats where
  fromRow = do
    categoryId <- field
    name <- field
    slug <- varchar <$> field
    description <- field
    createdAt <- field
    updatedAt <- field
    postCount <- field
    publishedPostCount <- field
    pure CategoryStats {..}

-- | 一覧系ストアドの行（最後の列が total_count）
data WithTotal a = WithTotal a Int

instance FromRow a => FromRow (WithTotal a) where
  fromRow = WithTotal <$> fromRow <*> field
