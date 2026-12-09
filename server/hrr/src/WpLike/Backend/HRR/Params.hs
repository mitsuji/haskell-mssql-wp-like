{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE NoDuplicateRecordFields #-}

-- | Records of values passed to write placeholders
--
-- 'makeRelationalRecord' generates per-field projections (nuLoginName', etc.),
-- which are used in statements as @ph ! nuLoginName'@.
--
-- Note: HRR placeholders receive values in the record's field order, in the order they appear in the SQL.
-- Order the fields as they are used in the SQL (INSERT: column order; UPDATE: SET order followed by WHERE)
-- and use each field exactly once.
module WpLike.Backend.HRR.Params where

import Data.Int (Int32)
import Data.Text (Text)
import Data.Time (LocalTime)
import Database.HDBC.Query.TH (makeRelationalRecord)
import GHC.Generics (Generic)

-- | Create a user (INSERT column order)
data NewUserRow = NewUserRow
  { nuLoginName :: Text
  , nuEmail :: Text
  , nuDisplayName :: Text
  , nuPasswordHash :: Text
  , nuRole :: Text
  , nuCreatedAt :: LocalTime
  , nuUpdatedAt :: LocalTime
  }
  deriving (Show, Generic)

-- | Update a user (SET order, then user_id for WHERE)
data UserChange = UserChange
  { ucEmail :: Text
  , ucDisplayName :: Text
  , ucRole :: Text
  , ucIsActive :: Bool
  , ucUpdatedAt :: LocalTime
  , ucUserId :: Int32
  }
  deriving (Show, Generic)

-- | Update a password
data PasswordChange = PasswordChange
  { pwPasswordHash :: Text
  , pwUpdatedAt :: LocalTime
  , pwUserId :: Int32
  }
  deriving (Show, Generic)

-- | Reassign a post's author (SET author_id, updated_at WHERE author_id)
data Reassign = Reassign
  { raNewAuthorId :: Int32
  , raUpdatedAt :: LocalTime
  , raOldAuthorId :: Int32
  }
  deriving (Show, Generic)

-- | Create a category
data NewCategoryRow = NewCategoryRow
  { ncName :: Text
  , ncSlug :: Text
  , ncDescription :: Maybe Text
  , ncCreatedAt :: LocalTime
  , ncUpdatedAt :: LocalTime
  }
  deriving (Show, Generic)

-- | Update a category
data CategoryChange = CategoryChange
  { ccName :: Text
  , ccSlug :: Text
  , ccDescription :: Maybe Text
  , ccUpdatedAt :: LocalTime
  , ccCategoryId :: Int32
  }
  deriving (Show, Generic)

-- | Create a post
data NewPostRow = NewPostRow
  { npAuthorId :: Int32
  , npTitle :: Text
  , npSlug :: Text
  , npExcerpt :: Maybe Text
  , npContent :: Text
  , npStatus :: Text
  , npPublishedAt :: Maybe LocalTime
  , npCreatedAt :: LocalTime
  , npUpdatedAt :: LocalTime
  }
  deriving (Show, Generic)

-- | Update a post
data PostChange = PostChange
  { pcTitle :: Text
  , pcSlug :: Text
  , pcExcerpt :: Maybe Text
  , pcContent :: Text
  , pcStatus :: Text
  , pcPublishedAt :: Maybe LocalTime
  , pcUpdatedAt :: LocalTime
  , pcPostId :: Int32
  }
  deriving (Show, Generic)

$(makeRelationalRecord ''NewUserRow)
$(makeRelationalRecord ''UserChange)
$(makeRelationalRecord ''PasswordChange)
$(makeRelationalRecord ''Reassign)
$(makeRelationalRecord ''NewCategoryRow)
$(makeRelationalRecord ''CategoryChange)
$(makeRelationalRecord ''NewPostRow)
$(makeRelationalRecord ''PostChange)
