{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE NoDuplicateRecordFields #-}

-- | 書き込みのプレースホルダーに渡す値のレコード
--
-- 'makeRelationalRecord' でフィールドごとの射影（nuLoginName' など）を作り、
-- 文の中で @ph ! nuLoginName'@ のように使う。
--
-- 注意: HRR のプレースホルダーは、SQL に現れる順に、レコードの列の順で値を渡す。
-- フィールドの並びを SQL での使う順（INSERT は列の順、UPDATE は SET の順のあとに WHERE）に
-- そろえ、各フィールドを 1 回ずつ使う。
module WpLike.Backend.HRR.Params where

import Data.Int (Int32)
import Data.Text (Text)
import Data.Time (LocalTime)
import Database.HDBC.Query.TH (makeRelationalRecord)
import GHC.Generics (Generic)

-- | ユーザーの作成（INSERT の列の順）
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

-- | ユーザーの更新（SET の順、最後に WHERE の user_id）
data UserChange = UserChange
  { ucEmail :: Text
  , ucDisplayName :: Text
  , ucRole :: Text
  , ucIsActive :: Bool
  , ucUpdatedAt :: LocalTime
  , ucUserId :: Int32
  }
  deriving (Show, Generic)

-- | パスワードの更新
data PasswordChange = PasswordChange
  { pwPasswordHash :: Text
  , pwUpdatedAt :: LocalTime
  , pwUserId :: Int32
  }
  deriving (Show, Generic)

-- | 記事の著者の付け替え（SET author_id, updated_at WHERE author_id）
data Reassign = Reassign
  { raNewAuthorId :: Int32
  , raUpdatedAt :: LocalTime
  , raOldAuthorId :: Int32
  }
  deriving (Show, Generic)

-- | カテゴリの作成
data NewCategoryRow = NewCategoryRow
  { ncName :: Text
  , ncSlug :: Text
  , ncDescription :: Maybe Text
  , ncCreatedAt :: LocalTime
  , ncUpdatedAt :: LocalTime
  }
  deriving (Show, Generic)

-- | カテゴリの更新
data CategoryChange = CategoryChange
  { ccName :: Text
  , ccSlug :: Text
  , ccDescription :: Maybe Text
  , ccUpdatedAt :: LocalTime
  , ccCategoryId :: Int32
  }
  deriving (Show, Generic)

-- | 記事の作成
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

-- | 記事の更新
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
