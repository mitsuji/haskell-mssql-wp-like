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

-- | persistent のエンティティ（既存のテーブル app.* に合わせて書く）
--
-- * テーブルは ../../sql で作るので、マイグレーション（mkMigrate）は作らない。
--   Web 用ログインの既定のスキーマが app なので、テーブル名にスキーマは付けない。
-- * 主キーは IDENTITY の int（Id Int sql=..._id。キーは DbUserKey :: Int -> DbUserId など）。
--   default= は DB が値を決める列であることを示す（insert に必要。値はマイグレーション用で、使わない）。
-- * users の password_hash は Web 用ログインから読めない（列の DENY）ので、読み取り用の DbUser には
--   書かない（persistent の SELECT は列を並べて書くので、ほかの列は読める）。作成とパスワードの更新は、
--   同じテーブルに password_hash を含めた書き込み用の DbUserAccount で行う（読み取りには使わない）。
-- * 一意の列（UniqueXxx）は getBy での重複の確認に使う。比較は DB の照合順序で行われる。
-- * role / status は文字列の列を 'Role' / 'PostStatus' として読み書きする（下の PersistField）。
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

-- 書き込み専用（SELECT すると password_hash の DENY で失敗する）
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
