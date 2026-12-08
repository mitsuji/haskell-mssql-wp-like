{-# LANGUAGE NoFieldSelectors #-}

-- | API で扱う値（DB のライブラリに依存しない）
--
-- 各バックエンドが DB の行をこれらの型に変換する。
-- JSON のキーはフィールド名を snake_case にしたもの（userId → user_id）。
module WpLike.Model
  ( -- * 値
    Role (..)
  , roleText
  , parseRole
  , PostStatus (..)
  , statusText
  , parseStatus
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
  , Page (..)
  ) where

import Data.Aeson
  ( FromJSON (..)
  , Options (..)
  , ToJSON (..)
  , camelTo2
  , defaultOptions
  , genericParseJSON
  , genericToEncoding
  , genericToJSON
  , withText
  )
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import GHC.Generics (Generic)

jsonOptions :: Options
jsonOptions = defaultOptions {fieldLabelModifier = camelTo2 '_', omitNothingFields = False}

------------------------------------------------------------------------------
-- 値（DB では varchar の文字列）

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

------------------------------------------------------------------------------
-- 行

-- | ユーザー（password_hash は含まない）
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

instance ToJSON User where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

-- | ログイン時に読むユーザーとパスワードハッシュ。JSON にはしない。
data AuthUser = AuthUser User Text

-- | 有効なセッションのユーザーと有効期限
data SessionUser = SessionUser User UTCTime

-- | 記事に付いたカテゴリ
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

-- | 記事（著者の表示名と、名前順のカテゴリ付き）
data Post = Post
  { postId :: Int
  , authorId :: Int
  , authorDisplayName :: Text
  , title :: Text
  , slug :: Text
  , excerpt :: Maybe Text
  , content :: Text
  , status :: PostStatus
  , publishedAt :: Maybe UTCTime
  , createdAt :: UTCTime
  , updatedAt :: UTCTime
  , categories :: [CategoryRef]
  }
  deriving stock (Show, Generic)

instance ToJSON Post where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

-- | カテゴリ
data Category = Category
  { categoryId :: Int
  , name :: Text
  , slug :: Text
  , description :: Maybe Text
  , createdAt :: UTCTime
  , updatedAt :: UTCTime
  }
  deriving stock (Show, Generic)

instance ToJSON Category where
  toJSON = genericToJSON jsonOptions
  toEncoding = genericToEncoding jsonOptions

-- | カテゴリと記事数（post_count は全記事、published_post_count は公開中の記事）
data CategoryStats = CategoryStats
  { categoryId :: Int
  , name :: Text
  , slug :: Text
  , description :: Maybe Text
  , createdAt :: UTCTime
  , updatedAt :: UTCTime
  , postCount :: Int
  , publishedPostCount :: Int
  }
  deriving stock (Show, Generic)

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
