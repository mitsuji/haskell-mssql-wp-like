{-# LANGUAGE NoFieldSelectors #-}

-- | DB アクセスの境界（バックエンドが実装する関数のレコード）
--
-- バックエンド（mssql-simple, HDBC, HRR, persistent）は、この 'Repo' を作って
-- 'WpLike.Server.runServer' に渡す。API・認証・JSON は共通（"WpLike.Api"）。
--
-- 共通の方針:
--
-- * 追加・更新・削除はストアドプロシージャで行う（業務ルールと権限は DB 側。
--   Web 用ログインにはテーブルへの書き込み権限がない）。
-- * パスワードハッシュとセッションは Web 用ログインから直接読めないので、ストアドで読む
--   （user_get_auth, session_get_user）。
-- * それ以外の読み取りは、各ライブラリらしい書き方でよい。結果（並び順・絞り込み・件数）は
--   ../sql/05_create_procedures.sql の一覧系ストアドと同じにする。
-- * 業務エラー（ストアドの THROW）は例外として投げ、classifyError で API のエラーにする。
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

-- | 管理画面の記事一覧の絞り込み（Nothing なら絞り込まない）
data PostListFilter = PostListFilter
  { status :: Maybe PostStatus
  , authorId :: Maybe Int
  , categoryId :: Maybe Int
  , search :: Maybe Text
    -- ^ タイトル・本文の部分一致
  }

-- | 一覧の関数は (offset, limit) を受け取り、(そのページの行, 総件数) を返す。
data Repo = Repo
  { backendName :: Text
    -- ^ GET /api/health で返す名前
  , ping :: IO ()
  , classifyError :: SomeException -> Maybe ApiError
    -- ^ DB の例外のうち、業務エラー（'WpLike.Error.fromDbError'）のもの
    -- * ユーザー
  , userCreate :: UserCreateReq -> Text -> IO User
    -- ^ 2 つ目の引数はパスワードハッシュ
  , userUpdate :: Int -> UserUpdateReq -> IO User
  , userSetPassword :: Int -> Text -> IO ()
    -- ^ そのユーザーのセッションは削除される
  , userGet :: Int -> IO (Maybe User)
  , userGetAuth :: Text -> IO (Maybe AuthUser)
    -- ^ ログイン名またはメールアドレスで探す
  , userList :: Int -> Int -> IO ([User], Int)
    -- ^ user_id 順
  , userDelete :: Int -> Maybe Int -> IO ()
    -- ^ 記事を持つユーザーは記事の引き継ぎ先が必要
    -- * セッション（session_id はトークンの SHA-256）
  , sessionCreate :: ByteString -> Int -> Int -> IO UTCTime
    -- ^ session_id, user_id, 有効期間（分） → 有効期限
  , sessionGetUser :: ByteString -> IO (Maybe SessionUser)
  , sessionDelete :: ByteString -> IO ()
    -- * カテゴリ
  , categoryList :: IO [CategoryStats]
    -- ^ 名前順
  , categoryCreate :: CategoryReq -> IO Category
  , categoryUpdate :: Int -> CategoryReq -> IO Category
  , categoryDelete :: Int -> IO ()
    -- * 記事（actor は操作するユーザー。編集できるかはストアドが判定する）
  , postCreate :: Int -> PostReq -> IO Post
  , postUpdate :: Int -> Int -> PostReq -> IO Post
    -- ^ actor, post_id
  , postDelete :: Int -> Int -> IO ()
    -- ^ actor, post_id
  , postGet :: Int -> IO (Maybe Post)
    -- ^ 管理画面用（状態を問わない）
  , postGetPublished :: Text -> IO (Maybe Post)
    -- ^ スラッグで、公開中（status = published かつ公開日時が過去）の記事だけ
  , postList :: PostListFilter -> Int -> Int -> IO ([Post], Int)
    -- ^ 更新日時の新しい順（同じなら post_id の大きい順）
  , postListPublished :: Maybe Text -> Int -> Int -> IO ([Post], Int)
    -- ^ カテゴリのスラッグで絞り込み。公開日時の新しい順（同じなら post_id の大きい順）
  }
