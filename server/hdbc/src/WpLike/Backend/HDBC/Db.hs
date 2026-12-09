-- | HDBC connection pool and transactions
--
-- HDBC-mssql connections are not auto-commit (@SET IMPLICIT_TRANSACTIONS ON@: a transaction starts
-- with the first statement and lasts until 'commit' or 'rollback').
-- 'withTransaction' makes one operation (one API call) one transaction,
-- committing on success and rolling back on exception. Read-only operations also end with commit.
module WpLike.Backend.HDBC.Db
  ( Db
  , newDb
  , newDbWith
  , withTransaction
  , ping
  , execProc
  ) where

import Control.Exception (SomeException, mask, onException, try)
import Control.Monad (void)
import Data.List (intercalate)
import Data.Pool (Pool, defaultPoolConfig, destroyResource, newPool, putResource, takeResource)
import Database.HDBC (SqlValue, commit, disconnect, quickQuery', rollback)
import Database.HDBC.MSSQL (ConnectSettings, Connection, Options, connectMSSQLWith, defaultOptions, rawConnection)
import Database.MSSQLServer.Connection (isBroken)

newtype Db = Db (Pool Connection)

-- | Create the connection pool. Connections are opened on use and closed after 300 seconds unused.
newDb :: ConnectSettings -> Int -> IO Db
newDb = newDbWith defaultOptions

-- | 'newDb' with HDBC-mssql driver options (e.g. 'Database.HDBC.MSSQL.optLastInsertId').
newDbWith :: Options -> ConnectSettings -> Int -> IO Db
newDbWith opts settings size = Db <$> newPool (defaultPoolConfig (connectMSSQLWith opts settings) disconnect 300 size)

-- | Borrow a connection from the pool and run in one transaction.
--
-- On exception, roll back and rethrow. Connections with broken communication are discarded instead of returned to the pool.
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

-- | Check that the DB is reachable
ping :: Db -> IO ()
ping db = withTransaction db $ \conn -> void (quickQuery' conn "SELECT 1" [])

-- | Call a stored procedure with named arguments and return the first result set.
--
-- Builds an @EXEC user_create \@login_name = ?, \@email = ?, ...@ statement and runs it with 'quickQuery''
-- (? is the HDBC placeholder). Returns an empty list if there is no result set.
execProc :: Connection -> String -> [(String, SqlValue)] -> IO [[SqlValue]]
execProc conn name args =
  quickQuery' conn sql (map snd args)
  where
    sql = "EXEC " <> name <> " " <> intercalate ", " [n <> " = ?" | (n, _) <- args]
