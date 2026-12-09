{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DerivingStrategies #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE QuasiQuotes #-}
{-# LANGUAGE StandaloneDeriving #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE UndecidableInstances #-}
{-# OPTIONS_GHC -Wno-orphans #-}

-- | persistent entities (written to match the existing tables app.*)
--
-- * The tables are created by ../../sql, so no migration (mkMigrate) is generated.
--   The web login's default schema is app, so table names are not schema-qualified.
-- * Primary keys are IDENTITY ints (Id Int sql=..._id; keys are DbUserKey :: Int -> DbUserId, etc.).
--   default= marks columns whose values are decided by the DB (required for insert; the value is for migrations and unused).
-- * users.password_hash cannot be read by the web login (column DENY), so it is not listed in the read-side DbUser
--   (persistent's SELECT lists columns explicitly, so the other columns can be read). Creating users and updating passwords
--   use the write-side DbUserAccount on the same table including password_hash (not used for reads).
-- * Unique columns (UniqueXxx) are used for duplicate checks with getBy. Comparison uses the DB collation.
-- * role / status string columns are read and written as 'Role' / 'PostStatus' (PersistField below).
module WpLike.Backend.Persistent.Schema where

import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Database.Persist
import Database.Persist.Sql
import Database.Persist.TH
import WpLike.Model (PostStatus, Role, parseRole, parseStatus, roleText, statusText)

instance PersistField Role where
  toPersistValue = PersistText . roleText
  fromPersistValue = \case
    PersistText t -> mapLeft T.pack (parseRole t)
    v -> Left ("role: unexpected " <> T.pack (show v))

instance PersistFieldSql Role where
  sqlType _ = SqlString

instance PersistField PostStatus where
  toPersistValue = PersistText . statusText
  fromPersistValue = \case
    PersistText t -> mapLeft T.pack (parseStatus t)
    v -> Left ("status: unexpected " <> T.pack (show v))

instance PersistFieldSql PostStatus where
  sqlType _ = SqlString

mapLeft :: (a -> b) -> Either a c -> Either b c
mapLeft f = either (Left . f) Right

share
  [mkPersist sqlSettings]
  [persistLowerCase|
DbUser sql=users
  Id Int sql=user_id default=IDENTITY
  loginName Text
  email Text
  displayName Text
  role Role
  isActive Bool
  createdAt UTCTime
  updatedAt UTCTime
  UniqueUserLoginName loginName
  UniqueUserEmail email
  deriving Show

-- Write-only (SELECTing it fails due to the DENY on password_hash)
DbUserAccount sql=users
  Id Int sql=user_id default=IDENTITY
  loginName Text
  email Text
  displayName Text
  passwordHash Text
  role Role
  isActive Bool
  createdAt UTCTime
  updatedAt UTCTime

DbCategory sql=categories
  Id Int sql=category_id default=IDENTITY
  name Text
  slug Text
  description Text Maybe
  createdAt UTCTime
  updatedAt UTCTime
  UniqueCategoryName name
  UniqueCategorySlug slug
  deriving Show

DbPost sql=posts
  Id Int sql=post_id default=IDENTITY
  authorId DbUserId
  title Text
  slug Text
  excerpt Text Maybe
  content Text
  status PostStatus
  publishedAt UTCTime Maybe
  createdAt UTCTime
  updatedAt UTCTime
  UniquePostSlug slug
  deriving Show

DbPostCategory sql=post_categories
  postId DbPostId
  categoryId DbCategoryId
  Primary postId categoryId
  deriving Show
|]
