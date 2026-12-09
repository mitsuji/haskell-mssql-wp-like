{-# LANGUAGE NoFieldSelectors #-}
-- | API errors and their conversion to HTTP responses
--
-- Response shape: @{ "error": "not_found", "message": "post not found." }@
module WpLike.Error
  ( ApiError (..)
  , badRequest
  , unauthorized
  , forbidden
  , notFound
  , conflict
  , internalError
  , fromDbError
  ) where

import Control.Exception (Exception)
import Data.Aeson (ToJSON (..), object, (.=))
import Data.Text (Text)
import Network.HTTP.Types
  ( Status
  , status400
  , status401
  , status403
  , status404
  , status409
  , status500
  )

data ApiError = ApiError
  { status :: Status
  , code :: Text
  , message :: Text
  }
  deriving stock (Show)

instance Exception ApiError

instance ToJSON ApiError where
  toJSON e = object ["error" .= e.code, "message" .= e.message]

badRequest, unauthorized, forbidden, notFound, conflict, internalError :: Text -> ApiError
badRequest = ApiError status400 "bad_request"
unauthorized = ApiError status401 "unauthorized"
forbidden = ApiError status403 "forbidden"
notFound = ApiError status404 "not_found"
conflict = ApiError status409 "conflict"
internalError = ApiError status500 "internal_error"

-- | Turn a SQL Server error number and message into an API error.
--
-- 50001-50005 are business errors THROWn by stored procedures (the convention in ../sql/05_create_procedures.sql).
-- Numbers outside the convention give 'Nothing' (treated as internal server errors).
-- The exception type differs per DB library, so extracting the number and message is up to each backend
-- (classifyError of 'WpLike.Repo.Repo').
fromDbError :: Int -> Text -> Maybe ApiError
fromDbError number msg = case number of
  50001 -> Just (badRequest msg)
  50002 -> Just (conflict msg)
  50003 -> Just (notFound msg)
  50004 -> Just (forbidden msg)
  50005 -> Just (conflict msg)
  -- Concurrent registrations that slipped past the pre-checks (unique constraint / unique index violation)
  2627 -> Just (conflict "already exists.")
  2601 -> Just (conflict "already exists.")
  _ -> Nothing
