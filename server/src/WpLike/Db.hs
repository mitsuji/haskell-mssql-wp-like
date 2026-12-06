-- | 接続プールとストアドの呼び出し
--
-- 追加・更新・削除はすべてストアド経由で行う（DB 側で Web 用ロールに書き込み権限がない）。
-- ログインユーザーの既定スキーマが app なので、ストアド名に app. は付けない。
module WpLike.Db
  ( Db
  , newDb
  , withConnection
  , procRows
  , procMaybe
  , procOne
  , procExec
  , ping
  , WithTotal (..)
  ) where

import Control.Exception (mask, onException, throwIO)
import Control.Monad (void)
import Data.Maybe (listToMaybe)
import Data.Pool
  ( Pool
  , defaultPoolConfig
  , destroyResource
  , newPool
  , putResource
  , takeResource
  )
import Data.Text (Text)
import Database.MSSQLServer.Connection (ConnectSettings, Connection, close, connectWith, isBroken)
import Database.MSSQLServer.Query
  ( FromRow (..)
  , Only (..)
  , Param
  , callProc
  , callProc_
  , field
  , nextResult
  , query_
  )
import WpLike.Error (internalError)

newtype Db = Db (Pool Connection)

-- | 接続プールを作る。接続は使うときに張り、300 秒使われなければ閉じる。
newDb :: ConnectSettings -> Int -> IO Db
newDb settings size =
  Db <$> newPool (defaultPoolConfig (connectWith settings) close 300 size)

-- | プールから接続を借りる。
--
-- SQL のエラー (THROW など) では接続はそのまま使えるので返却し、
-- 通信が壊れたときだけ捨てる。
withConnection :: Db -> (Connection -> IO a) -> IO a
withConnection (Db pool) act = mask $ \restore -> do
  (conn, local) <- takeResource pool
  let release = do
        broken <- isBroken conn
        if broken then destroyResource pool local conn else putResource local conn
  r <- restore (act conn) `onException` release
  release
  pure r

-- | ストアドを呼び、最初の結果セットの行を返す
procRows :: FromRow r => Db -> Text -> [Param] -> IO [r]
procRows db name ps = withConnection db $ \conn -> fst <$> callProc conn name ps nextResult

-- | 0 行または 1 行を返すストアド
procMaybe :: FromRow r => Db -> Text -> [Param] -> IO (Maybe r)
procMaybe db name ps = listToMaybe <$> procRows db name ps

-- | 必ず 1 行を返すストアド（0 行ならサーバー内部のエラー）
procOne :: FromRow r => Db -> Text -> [Param] -> IO r
procOne db name ps =
  procMaybe db name ps
    >>= maybe (throwIO (internalError ("procedure returned no rows: " <> name))) pure

-- | 結果セットを返さないストアド
procExec :: Db -> Text -> [Param] -> IO ()
procExec db name ps = withConnection db $ \conn -> void (callProc_ conn name ps)

-- | DB に接続できるか確かめる
ping :: Db -> IO ()
ping db = withConnection db $ \conn -> do
  _ <- query_ conn "SELECT 1" :: IO [Only Int]
  pure ()

-- | 一覧系ストアドの行（最後の列が total_count）
data WithTotal a = WithTotal a Int

instance FromRow a => FromRow (WithTotal a) where
  fromRow = WithTotal <$> fromRow <*> field
