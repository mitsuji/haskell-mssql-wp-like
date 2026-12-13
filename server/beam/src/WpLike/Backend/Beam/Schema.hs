{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE UndecidableInstances #-}
{-# OPTIONS_GHC -Wno-orphans #-}

-- | beam table definitions (written to match the existing tables app.*)
--
-- * The tables are created by ../../sql, so beam-migrate is not used. Table and column names are given
--   explicitly ('setEntityName' / 'modifyTableFields'; beam's default names would drop the table prefix,
--   e.g. @_userId@ would become @id@). The login's default schema is app, so names are not schema-qualified.
-- * Primary keys are IDENTITY ints: 'SqlSerial' 'Int32' (inserts give 'default_' for them).
--   beam-mssql has no instances for 'Int' (it asks for an explicitly sized type), so ids are 'Int32' here.
-- * Foreign keys are the referenced table's 'PrimaryKey' (posts.author_id is a @'PrimaryKey' 'UserT'@, etc.).
-- * users.password_hash cannot be read by the web roles (column DENY), and beam always lists the columns of a table
--   in SELECT (and in OUTPUT INSERTED), so users has two entities: '_users' for reads and updates (without password_hash)
--   and the write-only '_userAccounts' (with password_hash; never selected).
-- * role / status (varchar columns) are read and written as 'Role' / 'PostStatus' (instances below).
--   Values are sent as nvarchar parameters (beam-mssql sends every 'Text' as nvarchar); SQL Server converts the
--   varchar column for the comparison.
module WpLike.Backend.Beam.Schema
  ( -- * Tables
    UserT (..)
  , UserAccountT (..)
  , CategoryT (..)
  , PostT (..)
  , PostCategoryT (..)
  , PrimaryKey (..)
    -- * Database
  , WpDb (..)
  , wpDb
  ) where

import Data.Int (Int32)
import Data.Text (Text)
import Data.Time (UTCTime)
import Database.Beam
import Database.Beam.Backend.SQL (HasSqlValueSyntax (..), SqlSerial)
import Database.Beam.MSSQL (MSSQL)
import Database.Beam.MSSQL.Syntax (MSSQLValueSyntax)
import WpLike.Model (PostStatus, Role, parseRole, parseStatus, roleText, statusText)

------------------------------------------------------------------------------
-- role / status columns

instance HasSqlValueSyntax MSSQLValueSyntax Role where
  sqlValueSyntax = sqlValueSyntax . roleText

instance FromBackendRow MSSQL Role where
  fromBackendRow = fromBackendRow >>= either fail pure . parseRole

instance HasSqlEqualityCheck MSSQL Role

instance HasSqlValueSyntax MSSQLValueSyntax PostStatus where
  sqlValueSyntax = sqlValueSyntax . statusText

instance FromBackendRow MSSQL PostStatus where
  fromBackendRow = fromBackendRow >>= either fail pure . parseStatus

instance HasSqlEqualityCheck MSSQL PostStatus

------------------------------------------------------------------------------
-- users

-- | users without password_hash (reads, updates, deletes)
data UserT f = UserRow
  { _userId :: C f (SqlSerial Int32)
  , _userLoginName :: C f Text
  , _userEmail :: C f Text
  , _userDisplayName :: C f Text
  , _userRole :: C f Role
  , _userIsActive :: C f Bool
  , _userCreatedAt :: C f UTCTime
  , _userUpdatedAt :: C f UTCTime
  }
  deriving (Generic, Beamable)

instance Table UserT where
  data PrimaryKey UserT f = UserId (C f (SqlSerial Int32)) deriving (Generic, Beamable)
  primaryKey = UserId . _userId

-- | users with password_hash: only for INSERT and for UPDATE of password_hash (SELECTing it is denied)
data UserAccountT f = UserAccountRow
  { _accountId :: C f (SqlSerial Int32)
  , _accountLoginName :: C f Text
  , _accountEmail :: C f Text
  , _accountDisplayName :: C f Text
  , _accountPasswordHash :: C f Text
  , _accountRole :: C f Role
  , _accountIsActive :: C f Bool
  , _accountCreatedAt :: C f UTCTime
  , _accountUpdatedAt :: C f UTCTime
  }
  deriving (Generic, Beamable)

instance Table UserAccountT where
  data PrimaryKey UserAccountT f = UserAccountId (C f (SqlSerial Int32)) deriving (Generic, Beamable)
  primaryKey = UserAccountId . _accountId

------------------------------------------------------------------------------
-- categories

data CategoryT f = CategoryRow
  { _categoryId :: C f (SqlSerial Int32)
  , _categoryName :: C f Text
  , _categorySlug :: C f Text
  , _categoryDescription :: C f (Maybe Text)
  , _categoryCreatedAt :: C f UTCTime
  , _categoryUpdatedAt :: C f UTCTime
  }
  deriving (Generic, Beamable)

instance Table CategoryT where
  data PrimaryKey CategoryT f = CategoryId (C f (SqlSerial Int32)) deriving (Generic, Beamable)
  primaryKey = CategoryId . _categoryId

------------------------------------------------------------------------------
-- posts

data PostT f = PostRow
  { _postId :: C f (SqlSerial Int32)
  , _postAuthor :: PrimaryKey UserT f
  , _postTitle :: C f Text
  , _postSlug :: C f Text
  , _postExcerpt :: C f (Maybe Text)
  , _postContent :: C f Text
  , _postStatus :: C f PostStatus
  , _postPublishedAt :: C f (Maybe UTCTime)
  , _postCreatedAt :: C f UTCTime
  , _postUpdatedAt :: C f UTCTime
  }
  deriving (Generic, Beamable)

instance Table PostT where
  data PrimaryKey PostT f = PostId (C f (SqlSerial Int32)) deriving (Generic, Beamable)
  primaryKey = PostId . _postId

-- | post_categories (the many-to-many link; the primary key is both columns)
data PostCategoryT f = PostCategoryRow
  { _pcPost :: PrimaryKey PostT f
  , _pcCategory :: PrimaryKey CategoryT f
  }
  deriving (Generic, Beamable)

instance Table PostCategoryT where
  data PrimaryKey PostCategoryT f = PostCategoryId (PrimaryKey PostT f) (PrimaryKey CategoryT f)
    deriving (Generic, Beamable)
  primaryKey r = PostCategoryId (_pcPost r) (_pcCategory r)

------------------------------------------------------------------------------
-- Database

data WpDb f = WpDb
  { _users :: f (TableEntity UserT)
  , _userAccounts :: f (TableEntity UserAccountT)
  , _categories :: f (TableEntity CategoryT)
  , _posts :: f (TableEntity PostT)
  , _postCategories :: f (TableEntity PostCategoryT)
  }
  deriving (Generic, Database be)

wpDb :: DatabaseSettings MSSQL WpDb
wpDb =
  defaultDbSettings
    `withDbModification` WpDb
      { _users =
          setEntityName "users"
            <> modifyTableFields
              UserRow
                { _userId = "user_id"
                , _userLoginName = "login_name"
                , _userEmail = "email"
                , _userDisplayName = "display_name"
                , _userRole = "role"
                , _userIsActive = "is_active"
                , _userCreatedAt = "created_at"
                , _userUpdatedAt = "updated_at"
                }
      , _userAccounts =
          setEntityName "users"
            <> modifyTableFields
              UserAccountRow
                { _accountId = "user_id"
                , _accountLoginName = "login_name"
                , _accountEmail = "email"
                , _accountDisplayName = "display_name"
                , _accountPasswordHash = "password_hash"
                , _accountRole = "role"
                , _accountIsActive = "is_active"
                , _accountCreatedAt = "created_at"
                , _accountUpdatedAt = "updated_at"
                }
      , _categories =
          setEntityName "categories"
            <> modifyTableFields
              CategoryRow
                { _categoryId = "category_id"
                , _categoryName = "name"
                , _categorySlug = "slug"
                , _categoryDescription = "description"
                , _categoryCreatedAt = "created_at"
                , _categoryUpdatedAt = "updated_at"
                }
      , _posts =
          setEntityName "posts"
            <> modifyTableFields
              PostRow
                { _postId = "post_id"
                , _postAuthor = UserId "author_id"
                , _postTitle = "title"
                , _postSlug = "slug"
                , _postExcerpt = "excerpt"
                , _postContent = "content"
                , _postStatus = "status"
                , _postPublishedAt = "published_at"
                , _postCreatedAt = "created_at"
                , _postUpdatedAt = "updated_at"
                }
      , _postCategories =
          setEntityName "post_categories"
            <> modifyTableFields
              PostCategoryRow
                { _pcPost = PostId "post_id"
                , _pcCategory = CategoryId "category_id"
                }
      }
