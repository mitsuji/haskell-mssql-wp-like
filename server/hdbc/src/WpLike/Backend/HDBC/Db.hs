-- | HDBC の接続プールとトランザクション
--
-- HDBC-mssql の接続は自動コミットではない（@SET IMPLICIT_TRANSACTIONS ON@。最初の文で
-- トランザクションが始まり、'commit' か 'rollback' まで続く）。
-- 'withTransaction' は 1 回の操作（API の 1 呼び出し）を 1 つのトランザクションにして、
-- 成功したら commit、例外なら rollback する。読み取りだけの操作も commit で終える。
module WpLike.Backend.HDBC.Db
  ( Db
  , newDb
  , withTransaction
  , ping
  , execProc
  ) where

import Control.Exception (SomeException, mask, onException, try)
import Control.Monad (void)
import Data.List (intercalate)
import Data.Pool (Pool, defaultPoolConfig, destroyResource, newPool, putResource, takeResource)
import Database.HDBC (SqlValue, commit, disconnect, quickQuery', rollback)
import Database.HDBC.MSSQL (ConnectSettings, Connection, connectMSSQL, rawConnection)
import Database.MSSQLServer.Connection (isBroken)

newtype Db = Db (Pool Connection)

-- | 接続プールを作る。接続は使うときに張り、300 秒使われなければ閉じる。
newDb :: ConnectSettings -> Int -> IO Db
newDb settings size = Db <$> newPool (defaultPoolConfig (connectMSSQL settings) disconnect 300 size)

-- | プールから接続を借りて、1 つのトランザクションで実行する。
--
-- 例外なら rollback して投げ直す。通信が壊れた接続はプールに戻さず捨てる。
withTransaction :: Db -> (Connection -> IO a) -> IO a
withTransaction (Db pool) act = mask $ \restore -> do
  (conn, local) <- takeResource pool
  let release = do
        broken <- isBroken (rawConnection conn)
        if broken then destroyResource pool local conn else putResource local conn
      abort = do
        _ <- try (rollback conn) :: IO (Either SomeException ())
        release
  r <- restore (act conn <* commit conn) `onException` abort
  release
  pure r

-- | DB に接続できるか確かめる
ping :: Db -> IO ()
ping db = withTransaction db $ \conn -> void (quickQuery' conn "SELECT 1" [])

-- | ストアドを名前付きの引数で呼び、最初の結果セットを返す。
--
-- @EXEC user_create \@login_name = ?, \@email = ?, ...@ の文にして 'quickQuery''
-- で実行する（? は HDBC のプレースホルダー）。結果セットがなければ空のリスト。
execProc :: Connection -> String -> [(String, SqlValue)] -> IO [[SqlValue]]
execProc conn name args =
  quickQuery' conn sql (map snd args)
  where
    sql = "EXEC " <> name <> " " <> intercalate ", " [n <> " = ?" | (n, _) <- args]
