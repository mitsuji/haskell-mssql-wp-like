{-# LANGUAGE NoFieldSelectors #-}

-- | Business rules (used by the backends that write tables directly: hrr / persistent / beam)
--
-- The input validation and value derivation that the stored procedures (../../sql/05_create_procedures.sql)
-- perform inside the DB, as pure functions independent of the DB.
-- Error messages are the same as the stored procedures' (because the client translates them into Japanese by message).
--
-- The decisions and errors for checks that need DB reads (duplicates, existence, edit permission, "the last active admin") also live here;
-- each backend writes only the DB-reading part.
module WpLike.Rules
  ( -- * Strings
    trimSql
  , optionalText
  , isValidSlug
  , isValidEmail
    -- * Input validation (stored procedure error 50001)
  , NewUser (..)
  , validateUserCreate
  , validateUserUpdate
  , validateCategory
  , PostValues (..)
  , validatePost
    -- * Value derivation
  , publishedAtOnCreate
  , publishedAtOnUpdate
  , canEditPost
  , reducesActiveAdmins
  , defaultCategorySlug
    -- * Errors decided by reading the DB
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
-- Strings

-- | Same as SQL TRIM (removes only leading and trailing spaces; not tabs or newlines)
trimSql :: Text -> Text
trimSql = T.dropAround (== ' ')

-- | NULLIF(TRIM(x), '')
optionalText :: Maybe Text -> Maybe Text
optionalText m = case trimSql <$> m of
  Just t | not (T.null t) -> Just t
  _ -> Nothing

-- | Same as fn_is_valid_slug: only [a-z0-9-], no leading or trailing hyphen, no consecutive hyphens
isValidSlug :: Text -> Bool
isValidSlug s =
  not (T.null s)
    && T.all (\c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') s
    && T.head s /= '-'
    && T.last s /= '-'
    && not ("--" `T.isInfixOf` s)

-- | Same as email LIKE N'%_@_%': at least one character before and after @
isValidEmail :: Text -> Bool
isValidEmail s = any ok [1 .. T.length s - 2]
  where
    ok i = T.index s i == '@'

-- | Values exceeding the column length (stored procedure arguments truncate them, but writing directly fails, so check first)
tooLong :: Text -> Int -> Text -> Either ApiError ()
tooLong field n v
  | T.length v > n = Left (badRequest (field <> " is too long."))
  | otherwise = Right ()

------------------------------------------------------------------------------
-- Users

-- | A user to create (values with leading and trailing spaces removed)
data NewUser = NewUser
  { loginName :: Text
  , email :: Text
  , displayName :: Text
  , passwordHash :: Text
  , role :: Role
  }

-- | Input validation for user_create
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

-- | Input validation for user_update (returns values with leading and trailing spaces removed)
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

-- | Whether the update reduces the number of active admins (demotes or deactivates a currently active admin)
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
-- Categories

-- | The category used when a post specifies none (cannot be deleted or have its slug changed)
defaultCategorySlug :: Text
defaultCategorySlug = "uncategorized"

-- | Input validation for category_create / category_update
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
-- Posts

-- | Post values to write (published_at is the requested value; the actual value is decided by publishedAtOn*)
data PostValues = PostValues
  { title :: Text
  , slug :: Text
  , excerpt :: Maybe Text
  , content :: Text
  , status :: PostStatus
  , publishedAt :: Maybe UTCTime
  , categoryIds :: Maybe [Int]
  -- ^ Deduplicated. Nothing means "not specified" (Uncategorized on create, unchanged on update)
  }

-- | Input validation for post_create / post_update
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

-- | Publication time on create: the current time if published and not specified
publishedAtOnCreate :: PostValues -> UTCTime -> Maybe UTCTime
publishedAtOnCreate v now
  | v.status == Published = Just (fromMaybe now v.publishedAt)
  | otherwise = v.publishedAt

-- | Publication time on update: if published and not specified, the existing publication time or the current time
publishedAtOnUpdate :: PostValues -> Maybe UTCTime -> UTCTime -> Maybe UTCTime
publishedAtOnUpdate v existing now
  | v.status == Published = Just (fromMaybe now (maybe existing Just v.publishedAt))
  | otherwise = v.publishedAt

-- | Same as fn_can_edit_post: an active user; admin / editor can edit everything, author only their own posts
canEditPost :: User -> Int -> Bool
canEditPost actor authorId =
  actor.isActive && (actor.role `elem` [Admin, Editor] || actor.userId == authorId)

postNotFound, postSlugExists, actorNotActive, permissionDenied :: ApiError
postNotFound = notFound "post not found."
postSlugExists = conflict "slug already exists."
actorNotActive = forbidden "actor is not an active user."
permissionDenied = forbidden "permission denied."
