{-# OPTIONS_GHC -Wno-orphans #-}

-- | Receive stored procedure result rows as "WpLike.Model" types (mssql-simple's 'FromRow')
--
-- 'FromRow' receives by column order. The column order matches fn_user_rows / fn_post_rows in
-- ../sql/04_create_functions.sql and the result sets of ../sql/05_create_procedures.sql
-- (same order as test_util.*_row in ../sql/tests/01_test_util.sql).
--
-- "WpLike.Model" is independent of the DB library, so the instances are defined here (orphans).
module WpLike.Backend.MssqlSimple.Rows
  ( WithTotal (..)
  ) where

import Data.Aeson (eitherDecodeStrict)
import Data.Proxy (Proxy (..))
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import Database.MSSQLServer.Query (FromField (..), FromRow (..), ToParam (..), field)
import Database.Tds.Message (RawBytes, TypeInfo)
import WpLike.Model

-- | Read a varchar column as 'Text' (mssql-simple >= 0.7.3 decodes it with the code page of its collation).
varcharText :: TypeInfo -> RawBytes -> Either String Text
varcharText = fromField

instance FromField Role where fromField ti rb = varcharText ti rb >>= parseRole

instance ToParam Role where
  toParamValue = toParamValue . roleText
  nullParamValue _ = nullParamValue (Proxy :: Proxy Text)

instance FromField PostStatus where fromField ti rb = varcharText ti rb >>= parseStatus

instance ToParam PostStatus where
  toParamValue = toParamValue . statusText
  nullParamValue _ = nullParamValue (Proxy :: Proxy Text)

-- | Columns of fn_user_rows
instance FromRow User where
  fromRow =
    User <$> field <*> field <*> field <*> field <*> field <*> field <*> field <*> field

-- | A user_get_auth row (fn_user_rows columns + password_hash (varchar))
instance FromRow AuthUser where
  fromRow = AuthUser <$> fromRow <*> field

-- | A session_get_user row (fn_user_rows columns + expires_at)
instance FromRow SessionUser where
  fromRow = SessionUser <$> fromRow <*> field

-- | Decode the categories_json column (a JSON string) on receipt
newtype CategoryRefs = CategoryRefs [CategoryRef]

instance FromField CategoryRefs where
  fromField ti rb = do
    t <- fromField ti rb :: Either String Text
    CategoryRefs <$> eitherDecodeStrict (encodeUtf8 t)

-- | Columns of fn_post_rows
instance FromRow Post where
  fromRow = do
    postId <- field
    authorId <- field
    authorDisplayName <- field
    title <- field
    slug <- field
    excerpt <- field
    content <- field
    status <- field
    publishedAt <- field
    createdAt <- field
    updatedAt <- field
    CategoryRefs categories <- field
    pure Post {..}

-- | A category_create / category_update row
instance FromRow Category where
  fromRow = do
    categoryId <- field
    name <- field
    slug <- field
    description <- field
    createdAt <- field
    updatedAt <- field
    pure Category {..}

-- | A category_list row (with post counts)
instance FromRow CategoryStats where
  fromRow = do
    categoryId <- field
    name <- field
    slug <- field
    description <- field
    createdAt <- field
    updatedAt <- field
    postCount <- field
    publishedPostCount <- field
    pure CategoryStats {..}

-- | A row of a list stored procedure (the last column is total_count)
data WithTotal a = WithTotal a Int

instance FromRow a => FromRow (WithTotal a) where
  fromRow = WithTotal <$> fromRow <*> field
