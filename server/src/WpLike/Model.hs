{-# LANGUAGE NoFieldSelectors #-}
{-# LANGUAGE RecordWildCards #-}

-- | ストアドの結果の行と、API の JSON
--
-- 行の型 ('FromRow') は列の順序で受け取る。列の並びは
-- ../sql/04_create_functions.sql の fn_user_rows / fn_post_rows と
-- ../sql/05_create_procedures.sql の結果セットに合わせる
-- （../sql/tests/01_test_util.sql の test_util.*_row と同じ並び）。
--
-- JSON のキーはフィールド名を snake_case にしたもの（userId → user_id）。
module WpLike.Model
  ( -- * 値
    Role (..)
  , PostStatus (..)
    -- * 行
  , User (..)
  , AuthUser (..)
  , SessionUser (..)
  , CategoryRef (..)
  , Post (..)
  , Category (..)
  , CategoryStats (..)
    -- * リクエスト
  , LoginReq (..)
  , ChangePasswordReq (..)
  , UserCreateReq (..)
  , UserUpdateReq (..)
  , SetPasswordReq (..)
  , CategoryReq (..)
  , PostReq (..)
    -- * 応答
  , Slug (..)
  , Page (..)
  ) where

import Data.Aeson
  ( FromJSON (..)
  , Options (..)
  , ToJSON (..)
  , camelTo2
  , defaultOptions
  , eitherDecodeStrict
  , genericParseJSON
  , genericToEncoding
  , genericToJSON
  , withText
  )
import Data.Proxy (Proxy (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.ByteString (ByteString)
import Data.Text.Encoding (decodeLatin1, decodeUtf8', encodeUtf8)
import Data.Time (UTCTime)
import Database.MSSQLServer.Query (FromField (..), FromRow (..), ToParam (..), field)
import Database.Tds.Message (RawBytes, TypeInfo)
import GHC.Generics (Generic)

jsonOptions :: Options
jsonOptions = defaultOptions {fieldLabelModifier = camelTo2 '_', omitNothingFields = False}

------------------------------------------------------------------------------
-- 値

data Role = Admin | Editor | Author
  deriving stock (Show, Eq, Ord, Enum, Bounded)

roleText :: Role -> Text
roleText = \case
  Admin -> "admin"
  Editor -> "editor"
  Author -> "author"

parseRole :: Text -> Either String Role
parseRole = \case
  "admin" -> Right Admin
  "editor" -> Right Editor
  "author" -> Right Author
  t -> Left ("unknown role: " <> T.unpack t)

instance ToJSON Role where toJSON = toJSON . roleText
instance FromJSON Role where parseJSON = withText "role" (either fail pure . parseRole)
instance FromField Role where fromField ti rb = varcharText ti rb >>= parseRole
instance ToParam Role where
  toParamValue = toParamValue . roleText
  nullParamValue _ = nullParamValue (Proxy :: Proxy Text)

data PostStatus = Draft | Published | Private
  deriving stock (Show, Eq, Ord, Enum, Bounded)

statusText :: PostStatus -> Text
statusText = \case
  Draft -> "draft"
  Published -> "published"
  Private -> "private"

parseStatus :: Text -> Either String PostStatus
parseStatus = \case
  "draft" -> Right Draft
  "published" -> Right Published
  "private" -> Right Private
  t -> Left ("unknown status: " <> T.unpack t)

instance ToJSON PostStatus where toJSON = toJSON . statusText
instance FromJSON PostStatus where parseJSON = withText "status" (either fail pure . parseStatus)
instance FromField PostStatus where fromField ti rb = varcharText ti rb >>= parseStatus
instance ToParam PostStatus where
  toParamValue = toParamValue . statusText
  nullParamValue _ = nullParamValue (Proxy :: Proxy Text)

-- | スラッグ（DB では varchar。英小文字・数字・ハイフンだけ）
newtype Slug = Slug Text
  deriving stock (Show, Eq)
  deriving newtype (ToJSON, FromJSON)

instance FromField Slug where fromField ti rb = Slug <$> varcharText ti rb

-- | varchar の列を 'Text' で受け取る。
--
-- mssql-simple は varchar を 'ByteString' でしか受け取れない（'Text' は nvarchar だけ）。
-- varchar の列（role, status, slug, password_hash）は CHECK 制約などで ASCII に限っているので、
-- UTF-8（ASCII の上位互換）としてデコードする。
varcharText :: TypeInfo -> RawBytes -> Either String Text
varcharText ti rb = do
  b <- fromField ti rb :: Either String ByteString
  either (Left . show) Right (decodeUtf8' b)

------------------------------------------------------------------------------
-- 行

-- | fn_user_rows の列（password_hash は含まない）
data User = User
  { userId :: Int
  , loginName :: Text
  , email :: Text
  , displayName :: Text
  , role :: Role
  , isActive :: Bool
  , createdAt :: UTCTime
  , updatedAt :: UTCTime
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromRow)

instance ToJSON User where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

-- | user_get_auth の行（fn_user_rows の列 + password_hash）。JSON にはしない。
data AuthUser = AuthUser User Text

instance FromRow AuthUser where
  fromRow = AuthUser <$> fromRow <*> (decodeLatin1 <$> field)  -- password_hash は varchar

-- | session_get_user の行（fn_user_rows の列 + expires_at）
data SessionUser = SessionUser User UTCTime

instance FromRow SessionUser where
  fromRow = SessionUser <$> fromRow <*> field

-- | 記事に付いたカテゴリ（fn_post_rows の categories_json の要素）
data CategoryRef = CategoryRef
  { categoryId :: Int
  , name :: Text
  , slug :: Text
  }
  deriving stock (Show, Generic)

instance ToJSON CategoryRef where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

instance FromJSON CategoryRef where
  parseJSON = genericParseJSON jsonOptions

-- | categories_json 列（JSON 文字列）をデコードして受け取る
newtype CategoryRefs = CategoryRefs [CategoryRef]
  deriving stock (Show)

instance FromField CategoryRefs where
  fromField ti rb = do
    t <- fromField ti rb :: Either String Text
    CategoryRefs <$> eitherDecodeStrict (encodeUtf8 t)

-- | fn_post_rows の列
data Post = Post
  { postId :: Int
  , authorId :: Int
  , authorDisplayName :: Text
  , title :: Text
  , slug :: Slug
  , excerpt :: Maybe Text
  , content :: Text
  , status :: PostStatus
  , publishedAt :: Maybe UTCTime
  , createdAt :: UTCTime
  , updatedAt :: UTCTime
  , categories :: [CategoryRef]
  }
  deriving stock (Show, Generic)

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

instance ToJSON Post where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

-- | category_create / category_update の行
data Category = Category
  { categoryId :: Int
  , name :: Text
  , slug :: Slug
  , description :: Maybe Text
  , createdAt :: UTCTime
  , updatedAt :: UTCTime
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromRow)

instance ToJSON Category where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

-- | category_list の行（記事数付き）
data CategoryStats = CategoryStats
  { categoryId :: Int
  , name :: Text
  , slug :: Slug
  , description :: Maybe Text
  , createdAt :: UTCTime
  , updatedAt :: UTCTime
  , postCount :: Int
  , publishedPostCount :: Int
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromRow)

instance ToJSON CategoryStats where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

------------------------------------------------------------------------------
-- リクエスト（省略できる項目は Maybe）

-- | POST /api/auth/login。login はログイン名またはメールアドレス
data LoginReq = LoginReq
  { login :: Text
  , password :: Text
  }
  deriving stock (Generic)

instance FromJSON LoginReq where parseJSON = genericParseJSON jsonOptions

-- | PUT /api/auth/password
data ChangePasswordReq = ChangePasswordReq
  { currentPassword :: Text
  , newPassword :: Text
  }
  deriving stock (Generic)

instance FromJSON ChangePasswordReq where parseJSON = genericParseJSON jsonOptions

-- | POST /api/admin/users
data UserCreateReq = UserCreateReq
  { loginName :: Text
  , email :: Text
  , displayName :: Text
  , password :: Text
  , role :: Maybe Role
  }
  deriving stock (Generic)

instance FromJSON UserCreateReq where parseJSON = genericParseJSON jsonOptions

-- | PUT /api/admin/users/:id
data UserUpdateReq = UserUpdateReq
  { email :: Text
  , displayName :: Text
  , role :: Role
  , isActive :: Bool
  }
  deriving stock (Generic)

instance FromJSON UserUpdateReq where parseJSON = genericParseJSON jsonOptions

-- | PUT /api/admin/users/:id/password
newtype SetPasswordReq = SetPasswordReq
  { password :: Text
  }
  deriving stock (Generic)

instance FromJSON SetPasswordReq where parseJSON = genericParseJSON jsonOptions

-- | POST /api/admin/categories, PUT /api/admin/categories/:id
data CategoryReq = CategoryReq
  { name :: Text
  , slug :: Text
  , description :: Maybe Text
  }
  deriving stock (Generic)

instance FromJSON CategoryReq where parseJSON = genericParseJSON jsonOptions

-- | POST /api/admin/posts, PUT /api/admin/posts/:id
--
-- * status を省略すると draft
-- * published_at を省略して published にすると、現在時刻（更新時は元の公開日時）
-- * category_ids を省略すると、作成時は「未分類」、更新時は変更しない。[] なら「未分類」
data PostReq = PostReq
  { title :: Text
  , slug :: Text
  , excerpt :: Maybe Text
  , content :: Maybe Text
  , status :: Maybe PostStatus
  , publishedAt :: Maybe UTCTime
  , categoryIds :: Maybe [Int]
  }
  deriving stock (Generic)

instance FromJSON PostReq where parseJSON = genericParseJSON jsonOptions

------------------------------------------------------------------------------
-- 応答

-- | 一覧の 1 ページ
data Page a = Page
  { items :: [a]
  , total :: Int
  , page :: Int
  , perPage :: Int
  }
  deriving stock (Generic)

instance ToJSON a => ToJSON (Page a) where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions
