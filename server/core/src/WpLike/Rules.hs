{-# LANGUAGE NoFieldSelectors #-}

-- | 業務ルール（テーブルへ直接書き込むバックエンド hrr / persistent が使う）
--
-- ストアドプロシージャ（../../sql/05_create_procedures.sql）が DB の中で行っている
-- 入力チェックと値の決め方を、DB に依存しない純粋な関数にしたもの。
-- エラーのメッセージはストアドと同じ（クライアントがメッセージで日本語に直すので）。
--
-- DB を読む必要があるチェック（重複、存在、編集権限、「最後の admin」）の判定とエラーもここに置き、
-- DB を読む部分だけを各バックエンドが書く。
module WpLike.Rules
  ( -- * 文字列
    trimSql
  , optionalText
  , isValidSlug
  , isValidEmail
    -- * 入力チェック（ストアドの 50001）
  , NewUser (..)
  , validateUserCreate
  , validateUserUpdate
  , validateCategory
  , PostValues (..)
  , validatePost
    -- * 値の決め方
  , publishedAtOnCreate
  , publishedAtOnUpdate
  , canEditPost
  , reducesActiveAdmins
  , defaultCategorySlug
    -- * DB を読んで判定するエラー
  , userNotFound
  , loginNameExists
  , emailExists
  , lastAdminDemoted
  , lastAdminDeleted
  , reassignToSelf
  , userHasPosts
  , reassignToNotFound
  , categoryNotFound
  , categoryNameExists
  , categorySlugExists
  , defaultCategoryNotDeletable
  , defaultCategorySlugFixed
  , postNotFound
  , postSlugExists
  , actorNotActive
  , permissionDenied
  ) where

import Data.List (nub)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import WpLike.Error
import WpLike.Model

------------------------------------------------------------------------------
-- 文字列

-- | SQL の TRIM と同じ（前後の空白だけを取る。タブや改行は取らない）
trimSql :: Text -> Text
trimSql = T.dropAround (== ' ')

-- | NULLIF(TRIM(x), '')
optionalText :: Maybe Text -> Maybe Text
optionalText m = case trimSql <$> m of
  Just t | not (T.null t) -> Just t
  _ -> Nothing

-- | fn_is_valid_slug と同じ: [a-z0-9-] だけで、先頭・末尾がハイフンでなく、ハイフンが連続しない
isValidSlug :: Text -> Bool
isValidSlug s =
  not (T.null s)
    && T.all (\c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') s
    && T.head s /= '-'
    && T.last s /= '-'
    && not ("--" `T.isInfixOf` s)

-- | email LIKE N'%_@_%' と同じ: @ の前後に 1 文字以上
isValidEmail :: Text -> Bool
isValidEmail s = any ok [1 .. T.length s - 2]
  where
    ok i = T.index s i == '@'

-- | 列の長さを超える値（ストアドの引数では切り詰められるが、直接書き込むとエラーになるので先に検査する）
tooLong :: Text -> Int -> Text -> Either ApiError ()
tooLong field n v
  | T.length v > n = Left (badRequest (field <> " is too long."))
  | otherwise = Right ()

------------------------------------------------------------------------------
-- ユーザー

-- | 作成するユーザー（前後の空白を取った値）
data NewUser = NewUser
  { loginName :: Text
  , email :: Text
  , displayName :: Text
  , passwordHash :: Text
  , role :: Role
  }

-- | user_create の入力チェック
validateUserCreate :: UserCreateReq -> Text -> Either ApiError NewUser
validateUserCreate r passwordHash = do
  let u =
        NewUser
          { loginName = trimSql r.loginName
          , email = trimSql r.email
          , displayName = trimSql r.displayName
          , passwordHash = passwordHash
          , role = fromMaybe Author r.role
          }
  if any T.null [u.loginName, u.email, u.displayName, u.passwordHash]
    then Left (badRequest "login_name, email, display_name, password_hash are required.")
    else pure ()
  tooLong "login_name" 60 u.loginName
  tooLong "email" 254 u.email
  tooLong "display_name" 100 u.displayName
  if isValidEmail u.email then pure () else Left (badRequest "email is invalid.")
  pure u

-- | user_update の入力チェック（前後の空白を取った値を返す）
validateUserUpdate :: UserUpdateReq -> Either ApiError UserUpdateReq
validateUserUpdate r = do
  let u =
        UserUpdateReq
          { email = trimSql r.email
          , displayName = trimSql r.displayName
          , role = r.role
          , isActive = r.isActive
          }
  if T.null u.email || T.null u.displayName
    then Left (badRequest "email, display_name, is_active are required.")
    else pure ()
  tooLong "email" 254 u.email
  tooLong "display_name" 100 u.displayName
  if isValidEmail u.email then pure () else Left (badRequest "email is invalid.")
  pure u

-- | 更新でアクティブな admin が減るか（いまアクティブな admin を降格・無効化する）
reducesActiveAdmins :: User -> UserUpdateReq -> Bool
reducesActiveAdmins cur r = cur.role == Admin && cur.isActive && (r.role /= Admin || not r.isActive)

userNotFound, loginNameExists, emailExists, lastAdminDemoted, lastAdminDeleted :: ApiError
userNotFound = notFound "user not found."
loginNameExists = conflict "login_name already exists."
emailExists = conflict "email already exists."
lastAdminDemoted = conflict "cannot demote or deactivate the last active admin."
lastAdminDeleted = conflict "cannot delete the last active admin."

reassignToSelf, userHasPosts, reassignToNotFound :: ApiError
reassignToSelf = badRequest "reassign_to_user_id must be a different user."
userHasPosts = conflict "user has posts. specify reassign_to_user_id."
reassignToNotFound = notFound "reassign_to_user not found."

------------------------------------------------------------------------------
-- カテゴリ

-- | 記事にカテゴリを指定しないときのカテゴリ（削除もスラッグの変更もできない）
defaultCategorySlug :: Text
defaultCategorySlug = "uncategorized"

-- | category_create / category_update の入力チェック
validateCategory :: CategoryReq -> Either ApiError CategoryReq
validateCategory r = do
  let c = CategoryReq {name = trimSql r.name, slug = r.slug, description = optionalText r.description}
  if T.null c.name then Left (badRequest "name is required.") else pure ()
  tooLong "name" 100 c.name
  tooLong "slug" 200 c.slug
  mapM_ (tooLong "description" 1000) c.description
  if isValidSlug c.slug then pure () else Left (badRequest "slug is invalid.")
  pure c

categoryNotFound, categoryNameExists, categorySlugExists :: ApiError
categoryNotFound = notFound "category not found."
categoryNameExists = conflict "category name already exists."
categorySlugExists = conflict "category slug already exists."

defaultCategoryNotDeletable, defaultCategorySlugFixed :: ApiError
defaultCategoryNotDeletable = conflict "the default category cannot be deleted."
defaultCategorySlugFixed = conflict "the slug of the default category cannot be changed."

------------------------------------------------------------------------------
-- 記事

-- | 書き込む記事の値（published_at は要求された値。実際の値は publishedAtOn* で決める）
data PostValues = PostValues
  { title :: Text
  , slug :: Text
  , excerpt :: Maybe Text
  , content :: Text
  , status :: PostStatus
  , publishedAt :: Maybe UTCTime
  , categoryIds :: Maybe [Int]
  -- ^ 重複を除いたもの。Nothing は「指定なし」（作成では未分類、更新では変更しない）
  }

-- | post_create / post_update の入力チェック
validatePost :: PostReq -> Either ApiError PostValues
validatePost r = do
  let v =
        PostValues
          { title = trimSql r.title
          , slug = r.slug
          , excerpt = optionalText r.excerpt
          , content = fromMaybe "" r.content
          , status = fromMaybe Draft r.status
          , publishedAt = r.publishedAt
          , categoryIds = nub <$> r.categoryIds
          }
  if T.null v.title then Left (badRequest "title is required.") else pure ()
  tooLong "title" 200 v.title
  tooLong "slug" 200 v.slug
  mapM_ (tooLong "excerpt" 1000) v.excerpt
  if isValidSlug v.slug then pure () else Left (badRequest "slug is invalid.")
  pure v

-- | 作成時の公開日時: 公開で未指定なら現在時刻
publishedAtOnCreate :: PostValues -> UTCTime -> Maybe UTCTime
publishedAtOnCreate v now
  | v.status == Published = Just (fromMaybe now v.publishedAt)
  | otherwise = v.publishedAt

-- | 更新時の公開日時: 公開で未指定なら、既存の公開日時か現在時刻
publishedAtOnUpdate :: PostValues -> Maybe UTCTime -> UTCTime -> Maybe UTCTime
publishedAtOnUpdate v existing now
  | v.status == Published = Just (fromMaybe now (maybe existing Just v.publishedAt))
  | otherwise = v.publishedAt

-- | fn_can_edit_post と同じ: 有効なユーザーで、admin / editor ならすべて、author なら自分の記事
canEditPost :: User -> Int -> Bool
canEditPost actor authorId =
  actor.isActive && (actor.role `elem` [Admin, Editor] || actor.userId == authorId)

postNotFound, postSlugExists, actorNotActive, permissionDenied :: ApiError
postNotFound = notFound "post not found."
postSlugExists = conflict "slug already exists."
actorNotActive = forbidden "actor is not an active user."
permissionDenied = forbidden "permission denied."
