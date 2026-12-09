{-# LANGUAGE NoFieldSelectors #-}

-- | Values used by the API (independent of the DB library)
--
-- Each backend converts DB rows into these types.
-- JSON keys are the field names in snake_case (userId -> user_id).
module WpLike.Model
  ( -- * Values
    Role (..)
  , roleText
  , parseRole
  , PostStatus (..)
  , statusText
  , parseStatus
    -- * Rows
  , User (..)
  , AuthUser (..)
  , SessionUser (..)
  , CategoryRef (..)
  , Post (..)
  , Category (..)
  , CategoryStats (..)
    -- * Requests
  , LoginReq (..)
  , ChangePasswordReq (..)
  , UserCreateReq (..)
  , UserUpdateReq (..)
  , SetPasswordReq (..)
  , CategoryReq (..)
  , PostReq (..)
    -- * Responses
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
-- Values (varchar strings in the DB)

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
-- Rows

-- | A user (without password_hash)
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

-- | A user and password hash read at login. Not serialized to JSON.
data AuthUser = AuthUser User Text

-- | The user of a valid session and its expiration time
data SessionUser = SessionUser User UTCTime

-- | A category attached to a post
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

-- | A post (with the author's display name and categories ordered by name)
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

-- | A category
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

-- | A category with post counts (post_count is all posts, published_post_count is published posts)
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
-- Requests (optional fields are Maybe)

-- | POST /api/auth/login. login is a login name or an email address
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
-- * If status is omitted, draft
-- * If published_at is omitted and the post is published, the current time (on update, the original publication time)
-- * If category_ids is omitted, "Uncategorized" on create and unchanged on update. [] means "Uncategorized"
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
-- Responses

-- | One page of a list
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
