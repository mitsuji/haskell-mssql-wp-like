{-# LANGUAGE NoFieldSelectors #-}

-- | The DB access boundary (a record of functions implemented by a backend)
--
-- Each backend (mssql-simple, HDBC, HRR, persistent, beam) builds this 'Repo' and
-- passes it to 'WpLike.Server.runServer'. The API, authentication and JSON are shared ("WpLike.Api").
--
-- Common policy:
--
-- * Inserts, updates and deletes go through stored procedures (business rules and permissions live in the DB;
--   the web login has no write permission on the tables).
-- * Password hashes and sessions cannot be read directly by the web login, so they are read via stored procedures
--   (user_get_auth, session_get_user).
-- * Other reads may be written in whatever style is idiomatic for each library. The results (ordering, filtering, counts)
--   must match the list stored procedures in ../sql/05_create_procedures.sql.
-- * Business errors (THROW in stored procedures) are thrown as exceptions and turned into API errors by classifyError.
module WpLike.Repo
  ( Repo (..)
  , PostListFilter (..)
  ) where

import Control.Exception (SomeException)
import Data.ByteString (ByteString)
import Data.Text (Text)
import Data.Time (UTCTime)
import WpLike.Error (ApiError)
import WpLike.Model

-- | Filters for the admin post list (Nothing means no filter)
data PostListFilter = PostListFilter
  { status :: Maybe PostStatus
  , authorId :: Maybe Int
  , categoryId :: Maybe Int
  , search :: Maybe Text
    -- ^ Substring match on title and body
  }

-- | List functions take (offset, limit) and return (rows of that page, total count).
data Repo = Repo
  { backendName :: Text
    -- ^ Name returned by GET /api/health
  , ping :: IO ()
  , classifyError :: SomeException -> Maybe ApiError
    -- ^ The DB exceptions that are business errors ('WpLike.Error.fromDbError')
    -- * Users
  , userCreate :: UserCreateReq -> Text -> IO User
    -- ^ The second argument is the password hash
  , userUpdate :: Int -> UserUpdateReq -> IO User
  , userSetPassword :: Int -> Text -> IO ()
    -- ^ The user's sessions are deleted
  , userGet :: Int -> IO (Maybe User)
  , userGetAuth :: Text -> IO (Maybe AuthUser)
    -- ^ Look up by login name or email address
  , userList :: Int -> Int -> IO ([User], Int)
    -- ^ Ordered by user_id
  , userDelete :: Int -> Maybe Int -> IO ()
    -- ^ A user who has posts needs someone to take over the posts
    -- * Sessions (session_id is the SHA-256 of the token)
  , sessionCreate :: ByteString -> Int -> Int -> IO UTCTime
    -- ^ session_id, user_id, lifetime (minutes) -> expiration time
  , sessionGetUser :: ByteString -> IO (Maybe SessionUser)
  , sessionDelete :: ByteString -> IO ()
    -- * Categories
  , categoryList :: IO [CategoryStats]
    -- ^ Ordered by name
  , categoryCreate :: CategoryReq -> IO Category
  , categoryUpdate :: Int -> CategoryReq -> IO Category
  , categoryDelete :: Int -> IO ()
    -- * Posts (actor is the acting user; the stored procedure decides whether it may edit)
  , postCreate :: Int -> PostReq -> IO Post
  , postUpdate :: Int -> Int -> PostReq -> IO Post
    -- ^ actor, post_id
  , postDelete :: Int -> Int -> IO ()
    -- ^ actor, post_id
  , postGet :: Int -> IO (Maybe Post)
    -- ^ For the admin screens (any status)
  , postGetPublished :: Text -> IO (Maybe Post)
    -- ^ By slug, only published posts (status = published and publication time in the past)
  , postList :: PostListFilter -> Int -> Int -> IO ([Post], Int)
    -- ^ Newest update time first (ties broken by larger post_id first)
  , postListPublished :: Maybe Text -> Int -> Int -> IO ([Post], Int)
    -- ^ Filtered by category slug. Newest publication time first (ties broken by larger post_id first)
  }
