-- | Connection pool and stored procedure calls
--
-- All inserts, updates and deletes go through stored procedures (the web role has no write permission in the DB).
-- The login user's default schema is app, so stored procedure names are not prefixed with app.
module WpLike.Backend.MssqlSimple.Db
  ( Db
  , newDb
  , withConnection
  , procRows
  , procMaybe
  , procOne
  , procExec
  , ping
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
  , nextResult
  , query_
  )
import WpLike.Error (internalError)

newtype Db = Db (Pool Connection)

-- | Create the connection pool. Connections are opened on use and closed after 300 seconds unused.
newDb :: ConnectSettings -> Int -> IO Db
newDb settings size =
  Db <$> newPool (defaultPoolConfig (connectWith settings) close 300 size)

-- | Borrow a connection from the pool.
--
-- On SQL errors (THROW etc.) the connection is still usable, so it is returned;
-- it is discarded only when communication breaks.
withConnection :: Db -> (Connection -> IO a) -> IO a
withConnection (Db pool) act = mask $ \restore -> do
  (conn, local) <- takeResource pool
  let release = do
        broken <- isBroken conn
        if broken then destroyResource pool local conn else putResource local conn
  r <- restore (act conn) `onException` release
  release
  pure r

-- | Call a stored procedure and return the rows of the first result set
procRows :: FromRow r => Db -> Text -> [Param] -> IO [r]
procRows db name ps = withConnection db $ \conn -> fst <$> callProc conn name ps nextResult

-- | A stored procedure returning zero or one row
procMaybe :: FromRow r => Db -> Text -> [Param] -> IO (Maybe r)
procMaybe db name ps = listToMaybe <$> procRows db name ps

-- | A stored procedure that always returns one row (zero rows is an internal server error)
procOne :: FromRow r => Db -> Text -> [Param] -> IO r
procOne db name ps =
  procMaybe db name ps
    >>= maybe (throwIO (internalError ("procedure returned no rows: " <> name))) pure

-- | A stored procedure that returns no result set
procExec :: Db -> Text -> [Param] -> IO ()
procExec db name ps = withConnection db $ \conn -> void (callProc_ conn name ps)

-- | Check that the DB is reachable
ping :: Db -> IO ()
ping db = withConnection db $ \conn -> do
  _ <- query_ conn "SELECT 1" :: IO [Only Int]
  pure ()
