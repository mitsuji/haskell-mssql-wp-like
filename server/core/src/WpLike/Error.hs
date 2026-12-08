{-# LANGUAGE NoFieldSelectors #-}
-- | API のエラーと、その HTTP 応答への変換
--
-- 応答の形: @{ "error": "not_found", "message": "post not found." }@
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

-- | SQL Server のエラー番号とメッセージを API のエラーにする。
--
-- 50001〜50005 はストアドが THROW する業務エラー（../sql/05_create_procedures.sql の規約）。
-- 規約外の番号は 'Nothing'（サーバー内部のエラーとして扱う）。
-- 例外の型は DB のライブラリごとに違うので、番号とメッセージを取り出すのは各バックエンド
-- （'WpLike.Repo.Repo' の classifyError）。
fromDbError :: Int -> Text -> Maybe ApiError
fromDbError number msg = case number of
  50001 -> Just (badRequest msg)
  50002 -> Just (conflict msg)
  50003 -> Just (notFound msg)
  50004 -> Just (forbidden msg)
  50005 -> Just (conflict msg)
  -- 事前チェックをすり抜けた同時登録（ユニーク制約・ユニークインデックス違反）
  2627 -> Just (conflict "already exists.")
  2601 -> Just (conflict "already exists.")
  _ -> Nothing
